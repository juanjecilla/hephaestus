/*
 * audit_browser.js — advisory browser measurements for the ui-design skill.
 *
 * Paste into DevTools or inject with Playwright/Puppeteer, then call:
 *     window.__uiAudit()
 * Optional layout-shift watch while navigating/interacting:
 *     await window.__uiAudit.watchLayoutShift(1500)
 *
 * The result is a list of *candidates* plus facts. Computed styles and DOM
 * geometry cannot confirm intent, brand exceptions, or whether copy is good.
 * Verify visually and in code before changing anything.
 */
(function (root) {
  "use strict";

  var MAX_PER_RULE = 30;
  var RULE_IDS = [
    "copy-05",
    "copy-07",
    "copy-08",
    "copy-09",
    "copy-11",
    "copy-12",
    "copy-13",
    "copy-14",
    "visual-01",
    "visual-02",
    "visual-03",
    "visual-04",
    "visual-05",
    "visual-09",
    "visual-10",
    "visual-11",
    "visual-12",
    "visual-13",
    "visual-14",
    "hierarchy-02",
    "hierarchy-03",
    "layout-07",
    "layout-09",
    "layout-10",
    "layout-11",
    "layout-12",
    "layout-13",
    "behavior-02",
    "behavior-07",
    "behavior-09"
  ];

  /* Whether a CSS aspect-ratio value holds a ratio: `16 / 9`, `1.5` or `auto 4/3`, not `auto`. */
  function hasAspectRatio(value) {
    return /\d/.test(String(value || ""));
  }

  /* Whether `prop` ("width" or "height") of a media element is fixed before it loads: by its
     attribute, or by a CSS length. getComputedStyle cannot tell, since it returns used pixels for
     `auto` too; computedStyleMap keeps `auto` (and min-content, fit-content...) as a keyword, and
     it sees inline declarations, stylesheet rules and the attributes' presentational hints alike.
     A length or a calc() counts. A percentage counts for width only: a percentage height of a box
     whose own height is auto behaves as auto, so it reserves nothing. Without computedStyleMap
     (a mock DOM), the inline declaration is read instead. */
  function reservesDimension(el, prop) {
    if (el.hasAttribute && el.hasAttribute(prop)) return true;
    if (typeof el.computedStyleMap === "function") {
      try {
        var value = el.computedStyleMap().get(prop);
        if (!value) return false;
        if (typeof CSSKeywordValue !== "undefined" && value instanceof CSSKeywordValue) return false;
        if (typeof CSSUnitValue !== "undefined" && value instanceof CSSUnitValue) {
          return value.unit !== "percent" || prop === "width";
        }
        return typeof CSSMathValue !== "undefined" && value instanceof CSSMathValue;
      } catch (err) {
        /* fall through to the inline declaration */
      }
    }
    return isFixedLength(el.style && el.style[prop], prop);
  }

  function isFixedLength(value, prop) {
    var text = String(value || "").trim().toLowerCase();
    if (!text) return false;
    if (/^calc\(/.test(text)) return true;
    if (/^-?[\d.]+%$/.test(text)) return prop === "width";
    return /^-?[\d.]+[a-z]+$/.test(text) || /^0$/.test(text);
  }

  /* Whether text-align puts text at the right edge. `start` and `end` are logical: in a right-to-left
     box `start` is the right edge and `end` the left one. */
  function alignsRight(align, direction) {
    var rtl = direction === "rtl";
    return (
      align === "right" ||
      align === "-webkit-right" ||
      (align === "end" && !rtl) ||
      (align === "start" && rtl)
    );
  }

  /* CLS as the browser metric defines it: shifts are grouped into session windows (a window closes
     after a 1 s gap or once it spans 5 s), and the score is the largest window's sum, not the sum of
     every shift. Entries are { value, startTime } in start order. */
  function sessionWindowCls(entries) {
    var largest = 0;
    var current = 0;
    var first = null;
    var previous = null;
    entries.forEach(function (entry) {
      if (
        first === null ||
        entry.startTime - previous >= 1000 ||
        entry.startTime - first >= 5000
      ) {
        first = entry.startTime;
        current = 0;
      }
      current += entry.value;
      previous = entry.startTime;
      if (current > largest) largest = current;
    });
    return largest;
  }

  function clean(value) {
    return String(value == null ? "" : value).replace(/\s+/g, " ").trim();
  }

  function trunc(value, limit) {
    var text = clean(value);
    var max = limit || 220;
    return text.length <= max ? text : text.slice(0, max - 1) + "…";
  }

  /* CSS identifier escaping (CSSOM serialize-an-identifier). A leading digit
     or a digit after a leading "-" must be escaped as a code point, or the
     selector is invalid and querySelector cannot find the element. */
  function escapeIdent(value) {
    var str = String(value);
    if (typeof CSS !== "undefined" && CSS.escape) return CSS.escape(str);
    var out = "";
    for (var i = 0; i < str.length; i += 1) {
      var ch = str.charAt(i);
      var code = str.charCodeAt(i);
      if (code === 0) {
        out += "\uFFFD";
      } else if (
        (code >= 1 && code <= 31) || code === 127 ||
        (i === 0 && code >= 48 && code <= 57) ||
        (i === 1 && code >= 48 && code <= 57 && str.charCodeAt(0) === 45)
      ) {
        out += "\\" + code.toString(16) + " ";
      } else if (i === 0 && code === 45 && str.length === 1) {
        out += "\\-";
      } else if (
        code >= 128 || code === 45 || code === 95 ||
        (code >= 48 && code <= 57) || (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
      ) {
        out += ch;
      } else {
        out += "\\" + ch;
      }
    }
    return out;
  }

  /* DOM reads that a form's named controls cannot shadow. `<form id="invoice"><input name="id">`
     makes form.id the input element (forms override even inherited members such as tagName,
     parentElement and getAttribute), so the selector builder reads through the prototypes. */
  function protoGetter(proto, name) {
    var desc = proto ? Object.getOwnPropertyDescriptor(proto, name) : null;
    return desc && desc.get ? desc.get : null;
  }
  var ElementProto = typeof Element !== "undefined" ? Element.prototype : null;
  var NodeProto = typeof Node !== "undefined" ? Node.prototype : null;
  var getTagName = protoGetter(ElementProto, "tagName");
  var getParentElement = protoGetter(NodeProto, "parentElement");
  var getNodeType = protoGetter(NodeProto, "nodeType");
  var getChildren = protoGetter(ElementProto, "children");
  /* Chrome defines namespaceURI on Element.prototype; older engines had it on Node.prototype. */
  var getNamespaceURI = protoGetter(ElementProto, "namespaceURI") || protoGetter(NodeProto, "namespaceURI");
  var HTML_NS = "http://www.w3.org/1999/xhtml";

  function attrOf(el, name) {
    return ElementProto ? ElementProto.getAttribute.call(el, name) : el.getAttribute(name);
  }
  function tagOf(el) {
    return getTagName ? getTagName.call(el) : el.tagName;
  }
  function parentOf(el) {
    return getParentElement ? getParentElement.call(el) : el.parentElement;
  }
  function nodeTypeOf(el) {
    return getNodeType ? getNodeType.call(el) : el.nodeType;
  }
  function childrenOf(el) {
    return getChildren ? getChildren.call(el) : el.children;
  }
  function namespaceOf(el) {
    return getNamespaceURI ? getNamespaceURI.call(el) : el.namespaceURI;
  }
  /* A type selector as querySelector matches it. HTML element names match case-insensitively, but
     `tagName` upper-cases them, so they are lower-cased. SVG and MathML names are case-sensitive
     (`foreignObject`, `linearGradient`) and their `tagName` already has the right case: it is kept.
     An element with no namespace (a mock DOM) is treated as HTML. */
  function typeSelectorOf(el) {
    var ns = namespaceOf(el);
    var name = tagOf(el);
    return !ns || ns === HTML_NS ? name.toLowerCase() : name;
  }

  function selectorFor(el) {
    if (!el || nodeTypeOf(el) !== 1) return "";
    var id = attrOf(el, "id");
    if (id) return "#" + escapeIdent(id);
    var parts = [];
    var node = el;
    var guard = 0;
    while (
      node &&
      nodeTypeOf(node) === 1 &&
      node !== document.documentElement &&
      parts.length < 5 &&
      guard < 8
    ) {
      guard += 1;
      var part = typeSelectorOf(node);
      var classes = (attrOf(node, "class") || "")
        .trim()
        .split(/\s+/)
        .filter(function (c) {
          return (
            c &&
            !/^(is-|has-|active$|hover$|focus$|selected$|open$|disabled$)/.test(c)
          );
        })
        .slice(0, 2);
      if (classes.length) {
        part += "." + classes.map(escapeIdent).join(".");
      }
      var parent = parentOf(node);
      if (parent) {
        var nodeTag = tagOf(node);
        var siblings = Array.prototype.filter.call(childrenOf(parent), function (c) {
          return tagOf(c) === nodeTag;
        });
        if (siblings.length > 1) {
          part += ":nth-of-type(" + (siblings.indexOf(node) + 1) + ")";
        }
      }
      parts.unshift(part);
      node = parent;
    }
    return parts.join(" > ");
  }

  var MODERN_COLOR_RE = /^\s*(?:oklch|oklab|lab|lch|color)\(/i;
  var colorCanvas = null;

  /* Modern colour functions (oklch, oklab, lab, lch, color()) come back from
     getComputedStyle in their own syntax. The browser converts them to sRGB when a
     1x1 canvas paints them, so chroma and alpha are read from real channel values. */
  function srgbOf(value) {
    if (typeof document === "undefined" || !document.createElement) return null;
    if (!colorCanvas) {
      colorCanvas = document.createElement("canvas");
      colorCanvas.width = 1;
      colorCanvas.height = 1;
    }
    var ctx = colorCanvas.getContext("2d", { willReadFrequently: true });
    if (!ctx) return null;
    ctx.clearRect(0, 0, 1, 1);
    ctx.fillStyle = "#000000";
    ctx.fillStyle = value;
    ctx.fillRect(0, 0, 1, 1);
    var data = ctx.getImageData(0, 0, 1, 1).data;
    return { r: data[0], g: data[1], b: data[2], a: data[3] / 255 };
  }

  function colorInfo(value) {
    if (!value) return null;
    if (MODERN_COLOR_RE.test(String(value))) return srgbOf(String(value));
    var match = String(value).match(/rgba?\(([^)]+)\)/i);
    if (!match) return null;
    var parts = match[1]
      .trim()
      .split(/[\s,\/]+/)
      .filter(Boolean)
      .map(parseFloat);
    if (parts.length < 3 || parts.some(isNaN)) return null;
    return {
      r: parts[0],
      g: parts[1],
      b: parts[2],
      a: parts.length > 3 ? parts[3] : 1
    };
  }

  function alphaOf(value) {
    if (value === "transparent") return 0;
    var info = colorInfo(value);
    return info ? info.a : 1;
  }

  function sameColor(a, b, tolerance) {
    var ca = colorInfo(a);
    var cb = colorInfo(b);
    if (!ca || !cb) return a === b;
    var tol = tolerance == null ? 6 : tolerance;
    return (
      Math.abs(ca.r - cb.r) <= tol &&
      Math.abs(ca.g - cb.g) <= tol &&
      Math.abs(ca.b - cb.b) <= tol &&
      Math.abs(ca.a - cb.a) <= 0.05
    );
  }

  function parsePx(value) {
    var n = parseFloat(value);
    return isNaN(n) ? 0 : n;
  }

  function radiusPx(value) {
    if (!value || String(value).indexOf("%") !== -1) return 0;
    var n = parseFloat(value);
    return isNaN(n) ? 0 : n;
  }

  function firstFamily(value) {
    return clean(String(value || "").split(",")[0]).replace(/^["']|["']$/g, "");
  }

  function hasOwnText(el) {
    for (var i = 0; i < el.childNodes.length; i += 1) {
      var node = el.childNodes[i];
      if (node.nodeType === 3 && clean(node.textContent)) return true;
    }
    return false;
  }

  function ownText(el) {
    var chunks = [];
    for (var i = 0; i < el.childNodes.length; i += 1) {
      var node = el.childNodes[i];
      if (node.nodeType === 3) chunks.push(node.textContent || "");
    }
    return clean(chunks.join(" "));
  }

  function isVisible(el) {
    if (!el || nodeTypeOf(el) !== 1) return false;
    var tag = tagOf(el).toLowerCase();
    if (
      tag === "script" ||
      tag === "style" ||
      tag === "noscript" ||
      tag === "template" ||
      tag === "meta" ||
      tag === "link" ||
      tag === "head" ||
      tag === "title" ||
      tag === "option"
    ) {
      return false;
    }
    var style = window.getComputedStyle(el);
    if (
      style.display === "none" ||
      style.visibility === "hidden" ||
      style.visibility === "collapse"
    ) {
      return false;
    }
    var rect = Element.prototype.getBoundingClientRect.call(el);
    return rect.width >= 1 && rect.height >= 1;
  }

  function isVagueButton(label) {
    var cleaned = clean(label).replace(/[.!:;]+$/, "").toLowerCase();
    return (
      cleaned === "submit" ||
      cleaned === "ok" ||
      cleaned === "okay" ||
      cleaned === "confirm" ||
      cleaned === "go" ||
      cleaned === "proceed"
    );
  }

  function hasFullBorder(style) {
    var widths = [
      parsePx(style.borderTopWidth),
      parsePx(style.borderRightWidth),
      parsePx(style.borderBottomWidth),
      parsePx(style.borderLeftWidth)
    ];
    if (!widths.every(function (w) { return w >= 1; })) return false;
    return (
      alphaOf(style.borderTopColor) > 0 &&
      alphaOf(style.borderRightColor) > 0 &&
      alphaOf(style.borderBottomColor) > 0 &&
      alphaOf(style.borderLeftColor) > 0
    );
  }

  function hasVisibleSurface(style) {
    return (
      alphaOf(style.backgroundColor) > 0 ||
      (style.backgroundImage && style.backgroundImage !== "none") ||
      hasFullBorder(style)
    );
  }

  function isNeutralColor(info) {
    if (!info) return true;
    return Math.max(info.r, info.g, info.b) - Math.min(info.r, info.g, info.b) <= 12;
  }

  function hasColoredShadow(shadowValue) {
    if (!shadowValue || shadowValue === "none") return false;
    var colors = String(shadowValue).match(/(?:rgba?|oklch|oklab|lab|lch|color)\([^)]*\)/gi) || [];
    return colors.some(function (c) {
      var info = colorInfo(c);
      return info && info.a > 0 && !isNeutralColor(info);
    });
  }

  function isWarmLight(info) {
    return (
      info &&
      info.a > 0.5 &&
      info.r >= 225 &&
      info.g >= 210 &&
      info.b >= 180 &&
      info.r - info.b >= 8 &&
      info.r >= info.g
    );
  }

  function isTerracotta(info) {
    return (
      info &&
      info.a > 0.5 &&
      info.r >= 140 &&
      info.r <= 235 &&
      info.g >= 50 &&
      info.g <= 145 &&
      info.b >= 25 &&
      info.b <= 125 &&
      info.r > info.g + 35 &&
      info.g > info.b + 10
    );
  }

  function hasSerifStack(fontFamily) {
    var value = String(fontFamily || "");
    var pattern =
      /(?:^|[\s,"'])(?:ui-serif|serif|georgia|times new roman|times|garamond|palatino|playfair(?: display)?|baskerville|dm serif(?: display)?|cormorant(?: garamond)?|lora)\b/i;
    var parts = value.split(",");
    for (var i = 0; i < parts.length; i += 1) {
      var part = clean(parts[i]).replace(/^["']|["']$/g, "");
      if (pattern.test(" " + part)) return true;
    }
    return false;
  }

  function textLooksNumeric(value) {
    var text = clean(value);
    if (!text || text.length > 24) return false;
    return /^[$€£¥]?\s*-?[\d.,]+\s*(?:%|x)?$/.test(text);
  }

  function getLineHeight(style) {
    var lineHeight = style.lineHeight;
    if (!lineHeight || lineHeight === "normal") {
      return parsePx(style.fontSize) * 1.2;
    }
    return parsePx(lineHeight);
  }

  /* Lines of text an element's own text occupies: the client rects of a Range over its
     contents, grouped by top edge. Rects within half a line of each other share a line. */
  function renderedLineCount(el, lineH) {
    if (typeof document === "undefined" || typeof document.createRange !== "function") return 0;
    var range = document.createRange();
    range.selectNodeContents(el);
    var tops = Array.prototype.filter
      .call(range.getClientRects(), function (r) { return r.width > 0 && r.height > 0; })
      .map(function (r) { return r.top; })
      .sort(function (a, b) { return a - b; });
    var tolerance = Math.max(1, lineH / 2);
    var lines = 0;
    var lastTop = null;
    tops.forEach(function (top) {
      if (lastTop === null || top - lastTop > tolerance) lines += 1;
      lastTop = top;
    });
    return lines;
  }

  function visibleChildrenMatching(rootEl, selector) {
    return Array.prototype.filter.call(rootEl.querySelectorAll(selector), isVisible);
  }

  function hiddenScrollbarSelectors() {
    var out = [];
    function walk(rules) {
      if (!rules) return;
      for (var i = 0; i < rules.length; i += 1) {
        var rule = rules[i];
        /* The whole pseudo-element, not a part of it: ::-webkit-scrollbar-button or -thumb hidden
           leaves the bar itself on screen. */
        if (rule.selectorText && /::-webkit-scrollbar(?![-\w])/i.test(rule.selectorText)) {
          var css = rule.style && rule.style.cssText ? rule.style.cssText : "";
          // A zero dimension is 0, 0.0 or 0px exactly (0.5em and 0.75rem keep the bar visible). The
          // property name must start a declaration, so border-width and max-width do not count.
          if (/display\s*:\s*none|(?:^|[^-\w])(?:width|height)\s*:\s*0+(?:\.0+)?(?:px)?(?![\w.%])/i.test(css)) {
            out.push(rule.selectorText);
          }
        }
        if (rule.cssRules && rule.cssRules.length) walk(rule.cssRules);
      }
    }
    for (var s = 0; s < document.styleSheets.length; s += 1) {
      try {
        walk(document.styleSheets[s].cssRules);
      } catch (err) {
        // Cross-origin stylesheet; skip.
      }
    }
    return out;
  }

  function audit() {
    if (typeof document === "undefined" || !document.documentElement) {
      return {
        tool: "ui-design/audit_browser.js",
        version: 1,
        error: "No document available"
      };
    }

    var all = Array.prototype.slice.call(document.querySelectorAll("*"));
    var skippedElements = [];
    var visible = all.filter(function (node) {
      try {
        return isVisible(node);
      } catch (err) {
        skippedElements.push(selectorFor(node));
        return false;
      }
    });
    var styleCache = new Map();
    function cs(el) {
      var cached = styleCache.get(el);
      if (!cached) {
        cached = window.getComputedStyle(el);
        styleCache.set(el, cached);
      }
      return cached;
    }

    var findings = [];
    var findingCounts = {};
    var shown = {};
    function push(rule, target, evidence) {
      findingCounts[rule] = (findingCounts[rule] || 0) + 1;
      if ((shown[rule] || 0) >= MAX_PER_RULE) return;
      shown[rule] = (shown[rule] || 0) + 1;
      var selector =
        typeof target === "string" ? target : selectorFor(target) || "body";
      findings.push({
        rule: rule,
        selector: selector,
        evidence: trunc(evidence, 220)
      });
    }

    var bodyStyle = window.getComputedStyle(document.body || document.documentElement);
    var bodyBg = bodyStyle.backgroundColor;
    var fontSizes = new Set();
    var fontFamilies = new Set();
    var filledButtons = [];
    var finiteAnimated = [];
    var targetsForAlignment = [];
    var interBody = /^inter\b/i.test(clean(bodyStyle.fontFamily).replace(/^["']/, ""));
    var hasLucide = false;

    for (var i = 0; i < visible.length; i += 1) {
      /* A form's named controls can shadow any member of the form (`<input name="matches">`), and a
         shadowed one throws. The element is then skipped and counted, not the whole audit lost. */
      try {
        var el = visible[i];
        var style = cs(el);
        var tag = tagOf(el).toLowerCase();
        var rect = el.getBoundingClientRect();
        var classAttr = attrOf(el, "class") || "";

        if (hasOwnText(el) && tag !== "svg") {
          var size = parsePx(style.fontSize);
          if (size) fontSizes.add(Math.round(size * 10) / 10);
          var family = firstFamily(style.fontFamily);
          if (family) fontFamilies.add(family);
        }

        if (/lucide/i.test(classAttr) || /lucide/i.test(attrOf(el, "id") || "")) {
          hasLucide = true;
        }

        /* visual-02: gradients, colored shadow/glow, text glow. */
        var v2 = [];
        var bgImage = style.backgroundImage || "";
        if (/gradient\(/i.test(bgImage)) v2.push("gradient background");
        if (/gradient\(/i.test(style.borderImageSource || "")) v2.push("gradient border");
        if (hasColoredShadow(style.boxShadow)) v2.push("colored box-shadow");
        if (hasColoredShadow(style.textShadow)) v2.push("colored text-shadow");
        if (v2.length) push("visual-02", el, v2.join("; "));

        /* visual-01: colored/thick left border that differs from the other sides. */
        var leftWidth = parsePx(style.borderLeftWidth);
        if (
          leftWidth >= 2 &&
          style.borderLeftStyle !== "none" &&
          alphaOf(style.borderLeftColor) > 0
        ) {
          var allSidesSame =
            parsePx(style.borderTopWidth) === leftWidth &&
            parsePx(style.borderRightWidth) === leftWidth &&
            parsePx(style.borderBottomWidth) === leftWidth &&
            sameColor(style.borderTopColor, style.borderLeftColor) &&
            sameColor(style.borderRightColor, style.borderLeftColor) &&
            sameColor(style.borderBottomColor, style.borderLeftColor);
          if (!allSidesSame) {
            push(
              "visual-01",
              el,
              "left border " + style.borderLeftWidth + " " + style.borderLeftColor
            );
          }
        }

        /* visual-03: pulse/ping indicators. */
        var animNames = String(style.animationName || "none")
          .split(",")
          .map(clean)
          .filter(function (n) { return n && n !== "none"; });
        var iterations = String(style.animationIterationCount || "")
          .split(",")
          .map(clean);
        var hasInfinite = iterations.indexOf("infinite") !== -1;
        if (
          /\banimate-(?:pulse|ping)\b/.test(classAttr) ||
          animNames.some(function (n) { return /pulse|ping|blink|throb|breathe/i.test(n); }) ||
          (hasInfinite && rect.width <= 24 && rect.height <= 24 && radiusPx(style.borderRadius) >= rect.width / 2 - 1)
        ) {
          push(
            "visual-03",
            el,
            "animations=" + animNames.join(",") + " iterations=" + iterations.join(",")
          );
        }

        /* behavior-07: collect finite animations for a page-level heuristic. */
        if (
          animNames.length &&
          !hasInfinite &&
          parseFloat(style.animationDuration) > 0
        ) {
          finiteAnimated.push(el);
        }

        /* visual-05: sparkle icon references. */
        var href =
          attrOf(el, "href") ||
          attrOf(el, "xlink:href") ||
          attrOf(el, "data-icon") ||
          "";
        var sparkleHaystack = [
          classAttr,
          attrOf(el, "id") || "",
          attrOf(el, "aria-label") || "",
          attrOf(el, "title") || "",
          href
        ].join(" ");
        var own = ownText(el);
        var leafText = el.children.length === 0 ? clean(el.textContent) : own;
        if (
          /sparkle|auto[-_ ]?awesome/i.test(sparkleHaystack) ||
          (el.children.length === 0 && /^(?:auto_awesome|sparkles?|✨)$/i.test(leafText))
        ) {
          push("visual-05", el, "sparkle icon reference: " + (sparkleHaystack || leafText));
        }

        /* visual-11: decorative repeating/grid backgrounds. */
        if (
          /repeating-(?:linear|radial)-gradient\(/i.test(bgImage) ||
          /\b(?:bg-grid|grid-bg|bg-dots|dot-grid|grid-pattern)\b/.test(classAttr)
        ) {
          push("visual-11", el, "grid/repeating background pattern");
        }

        /* visual-04: emoji in controls/navigation. */
        if (
          el.matches &&
          el.matches('button, a, [role="button"], summary, label, nav')
        ) {
          var controlText = clean(el.innerText || el.textContent || el.value || "");
          if (controlText && /\p{Extended_Pictographic}/u.test(controlText)) {
            push("visual-04", el, 'emoji in control: "' + controlText + '"');
          }
        }

        /* copy-05: vague button labels. */
        if (
          el.matches &&
          el.matches(
            'button, a, [role="button"], input[type="submit"], input[type="button"], input[type="reset"]'
          )
        ) {
          var buttonLabel =
            tag === "input"
              ? clean(el.value || "")
              : clean(el.innerText || attrOf(el, "aria-label") || "");
          if (isVagueButton(buttonLabel)) {
            push("copy-05", el, 'vague button label "' + buttonLabel + '"');
          }
        }

        /* copy-07: tiny tracked uppercase eyebrow. */
        if (hasOwnText(el)) {
          var eyebrowText = ownText(el);
          var ls = parseFloat(style.letterSpacing);
          if (
            eyebrowText &&
            eyebrowText.length <= 40 &&
            style.textTransform === "uppercase" &&
            parsePx(style.fontSize) <= 14 &&
            !isNaN(ls) &&
            ls > 0.2
          ) {
            push("copy-07", el, 'uppercase tracked label "' + eyebrowText + '"');
          }
        }

        /* copy-09: standalone zero-padded numbering. */
        if (hasOwnText(el) && /^0[1-9][.)]?$/.test(ownText(el))) {
          push("copy-09", el, 'zero-padded number "' + ownText(el) + '"');
        }

        /* copy-08: separator characters joining words. */
        if (hasOwnText(el) && !el.closest("pre, code")) {
          var sepText = ownText(el);
          if (
            sepText.length >= 3 &&
            sepText.length <= 140 &&
            (/[·•¶§]/.test(sepText) || /\w\s*\|\s*\w/.test(sepText))
          ) {
            push("copy-08", el, 'separator copy "' + sepText + '"');
          }
        }

        /* hierarchy-03: arrows appended to buttons. */
        if (
          el.matches &&
          el.matches('button, [role="button"], input[type="submit"]')
        ) {
          var arrowLabel =
            tag === "input" ? clean(el.value || "") : clean(el.innerText || "");
          if (/[\u2192\u2794\u279C\u27A1\u279E]$|->$/.test(arrowLabel)) {
            push("hierarchy-03", el, 'arrow in button "' + arrowLabel + '"');
          }
        }

        /* hierarchy-02: collect filled primary-like controls. */
        if (
          el.matches &&
          el.matches(
            'button, [role="button"], input[type="submit"], input[type="button"]'
          ) &&
          !el.disabled &&
          attrOf(el, "aria-disabled") !== "true"
        ) {
          var bg = colorInfo(style.backgroundColor);
          if (bg && bg.a > 0.05) {
            var bgSameAsPage = sameColor(style.backgroundColor, bodyBg, 4);
            if (!bgSameAsPage || tag !== "button") {
              filledButtons.push({
                el: el,
                label: clean(el.innerText || el.value || attrOf(el, "aria-label") || "")
              });
            }
          }
        }

        /* visual-09: nested full borders on layout containers. */
        if (
          el.matches &&
          el.matches("div, section, article, aside, form, fieldset, main, li") &&
          hasFullBorder(style)
        ) {
          var ancestor = el.parentElement;
          var depth = 0;
          while (ancestor && ancestor !== document.body && depth < 6) {
            if (ancestor.matches && ancestor.matches("table, tr, td, th")) {
              ancestor = ancestor.parentElement;
              depth += 1;
              continue;
            }
            var ancestorStyle = cs(ancestor);
            if (hasFullBorder(ancestorStyle)) {
              push(
                "visual-09",
                el,
                "nested border inside " + selectorFor(ancestor)
              );
              break;
            }
            ancestor = ancestor.parentElement;
            depth += 1;
          }
        }

        /* visual-10: bordered inputs repeated inside cells. */
        if (
          el.matches &&
          el.matches("input, select, textarea") &&
          el.closest("td, th, [role='cell'], [role='gridcell']") &&
          document.activeElement !== el &&
          (alphaOf(style.borderTopColor) > 0 ||
            alphaOf(style.borderBottomColor) > 0 ||
            alphaOf(style.borderLeftColor) > 0 ||
            alphaOf(style.borderRightColor) > 0) &&
          (parsePx(style.borderTopWidth) > 0 ||
            parsePx(style.borderBottomWidth) > 0 ||
            parsePx(style.borderLeftWidth) > 0 ||
            parsePx(style.borderRightWidth) > 0)
        ) {
          push("visual-10", el, "always-bordered input inside table cell");
        }

        /* layout-10: media without reserved dimensions/ratio. A dimension is reserved by its
           attribute or by a CSS length, inline or from a stylesheet; both must be. */
        if (
          el.matches &&
          el.matches("img, video, iframe") &&
          !(reservesDimension(el, "width") && reservesDimension(el, "height"))
        ) {
          /* The computed value reflects an inline declaration and a stylesheet one alike. A ratio
             reserves space whether or not `auto` comes with it (`auto 16 / 9` uses 16/9 until the
             media loads); `auto` alone reserves nothing before then. */
          if (!hasAspectRatio(style.aspectRatio) && !hasAspectRatio(el.style && el.style.aspectRatio)) {
            push("layout-10", el, "no fixed width and height (attributes or CSS lengths) or aspect-ratio");
          }
        }

        /* layout-11: squeezed/clipped text. */
        if (
          el.matches &&
          el.matches(
            "p, span, h1, h2, h3, h4, a, button, label, td, th, div, li"
          ) &&
          !el.querySelector("p, div, section, article, ul, ol, table")
        ) {
          var squeezedText = clean(el.innerText || el.textContent || "");
          if (
            squeezedText.length > 0 &&
            ["auto", "scroll"].indexOf(style.overflowX) === -1 &&
            el.clientWidth > 0 &&
            el.scrollWidth > el.clientWidth + 1
          ) {
            push(
              "layout-11",
              el,
              "content wider than box (" + el.scrollWidth + " > " + el.clientWidth + ")"
            );
          }
        }

        /* layout-13: concentric radius mismatch. */
        if (hasVisibleSurface(style)) {
          var childRadius = radiusPx(style.borderTopLeftRadius);
          var parentEl = el.parentElement;
          if (childRadius > 0 && parentEl && parentEl !== document.body) {
            var parentStyle = cs(parentEl);
            var parentRadius = radiusPx(parentStyle.borderTopLeftRadius);
            if (parentRadius > 4 && hasVisibleSurface(parentStyle)) {
              var parentRect = parentEl.getBoundingClientRect();
              var gap = Math.min(
                rect.left - parentRect.left,
                parentRect.right - rect.right,
                rect.top - parentRect.top,
                parentRect.bottom - rect.bottom
              );
              if (gap >= 0 && gap < parentRadius) {
                var expected = Math.max(0, parentRadius - gap);
                if (Math.abs(childRadius - expected) > 2.5) {
                  push(
                    "layout-13",
                    el,
                    "parent radius " + parentRadius + "px, gap " + gap + "px, child radius " +
                      childRadius + "px, expected " + expected + "px"
                  );
                }
              }
            }
          }
        }

        /* alignment collection for layout-07. */
        if (
          el.matches &&
          el.matches("h1, h2, h3, input, select, textarea, button") &&
          (!document.querySelector("main") || el.closest("main"))
        ) {
          var kind =
            /^H[1-3]$/.test(tagOf(el))
              ? "heading"
              : tag === "button"
              ? "button"
              : "control";
          targetsForAlignment.push({
            el: el,
            left: Math.round(rect.left * 10) / 10,
            right: Math.round(rect.right * 10) / 10,
            kind: kind
          });
        }
      } catch (err) {
        skippedElements.push(selectorFor(visible[i]));
      }
    }

    /* hierarchy-02: more than one filled primary-like control. */
    if (filledButtons.length > 1) {
      var primaryNames = filledButtons
        .slice(0, 5)
        .map(function (item) {
          return '"' + (item.label || "(icon)") + '"';
        })
        .join(", ");
      push(
        "hierarchy-02",
        filledButtons[0].el,
        filledButtons.length + " filled primary-like controls: " + primaryNames
      );
    }

    /* visual-13: Inter + Lucide default combination. */
    if (interBody && hasLucide) {
      push(
        "visual-13",
        "body",
        "body font is Inter and Lucide icons are present (unmodified generator default?)"
      );
    }

    /* visual-12: warm-beige + serif heading + terracotta accent template. */
    var pageBg = colorInfo(bodyStyle.backgroundColor);
    var beigeEl = null;
    if (isWarmLight(pageBg)) {
      beigeEl = document.body || document.documentElement;
    } else {
      var mainEl = document.querySelector("main, [role='main']");
      if (mainEl && isVisible(mainEl) && isWarmLight(colorInfo(cs(mainEl).backgroundColor))) {
        beigeEl = mainEl;
      }
    }
    if (beigeEl) {
      var serifHeading = null;
      var headings = visibleChildrenMatching(document, "h1, h2, h3");
      for (var h = 0; h < headings.length; h += 1) {
        if (hasSerifStack(cs(headings[h]).fontFamily)) {
          serifHeading = headings[h];
          break;
        }
      }
      var terracottaEl = null;
      for (var t = 0; t < visible.length; t += 1) {
        var tBg = colorInfo(cs(visible[t]).backgroundColor);
        if (isTerracotta(tBg)) {
          terracottaEl = visible[t];
          break;
        }
      }
      if (serifHeading && terracottaEl) {
        push(
          "visual-12",
          beigeEl,
          "warm light page + serif heading (" + firstFamily(cs(serifHeading).fontFamily) +
            ") + terracotta accent (" + cs(terracottaEl).backgroundColor + ")"
        );
      }
    }

    /* visual-14: too many distinct font sizes. */
    var sortedSizes = Array.from(fontSizes).sort(function (a, b) { return a - b; });
    if (sortedSizes.length > 5) {
      push(
        "visual-14",
        "body",
        sortedSizes.length + " distinct font sizes: " + sortedSizes.join(", ") + "px"
      );
    }

    /* behavior-07: page-level finite entrance animation heuristic. */
    if (finiteAnimated.length >= 3) {
      push(
        "behavior-07",
        finiteAnimated[0],
        finiteAnimated.length + " elements run finite CSS animations on the page"
      );
    }

    /* layout-07: heading/control edges 1–8px apart. */
    var edgeGroups = new Map();
    targetsForAlignment.forEach(function (item) {
      var key = String(item.left);
      if (!edgeGroups.has(key)) edgeGroups.set(key, []);
      edgeGroups.get(key).push(item);
    });
    var sortedEdges = Array.from(edgeGroups.keys())
      .map(parseFloat)
      .sort(function (a, b) { return a - b; });
    /* Every pair is counted. push() caps what is listed (MAX_PER_RULE), not the total. */
    for (var e1 = 0; e1 < sortedEdges.length; e1 += 1) {
      for (var e2 = e1 + 1; e2 < sortedEdges.length; e2 += 1) {
        var delta = sortedEdges[e2] - sortedEdges[e1];
        if (delta > 8) break;
        if (delta < 1) continue;
        var groupA = edgeGroups.get(String(sortedEdges[e1]));
        var groupB = edgeGroups.get(String(sortedEdges[e2]));
        var a = groupA[0];
        var b = groupB[0];
        if (a.kind === b.kind) {
          var altA = groupA.find(function (it) { return it.kind !== b.kind; });
          var altB = groupB.find(function (it) { return it.kind !== a.kind; });
          // One alternate is enough when it makes the kinds differ.
          if (altA) { a = altA; }
          else if (altB) { b = altB; }
          else continue;
        }
        push(
          "layout-07",
          a.el,
          "edges " + sortedEdges[e1] + "px (" + a.kind + ") and " + sortedEdges[e2] +
            "px (" + b.kind + "; " + selectorFor(b.el) + ") are " + delta + "px apart"
        );
      }
    }

    /* Tables: layout-12 numeric alignment/tabular figures, layout-09 wrapping. */
    var tables = visibleChildrenMatching(document, "table");
    for (var tb = 0; tb < tables.length; tb += 1) {
      var table = tables[tb];
      var rows = Array.prototype.filter.call(table.querySelectorAll("tr"), isVisible);
      var columns = {};
      rows.forEach(function (row) {
        var cells = Array.prototype.filter.call(row.children, isVisible);
        var rowIsHeader =
          row.parentElement &&
          row.parentElement.tagName &&
          row.parentElement.tagName.toLowerCase() === "thead";
        cells.forEach(function (cell, index) {
          var idx = cell.cellIndex != null ? cell.cellIndex : index;
          /* A row-header <th> is skipped on its own; the data cells after it still count. */
          var isHeader = rowIsHeader || cell.tagName.toLowerCase() === "th";
          if (!columns[idx]) columns[idx] = { data: [], numeric: [] };
          if (!isHeader) {
            var cellText = clean(cell.innerText || cell.textContent || "");
            if (cellText) {
              columns[idx].data.push({ cell: cell, text: cellText });
              if (textLooksNumeric(cellText)) columns[idx].numeric.push(cell);
            }
          }
        });
      });
      Object.keys(columns).forEach(function (key) {
        var column = columns[key];
        if (
          column.numeric.length > 0 &&
          column.numeric.length >= Math.ceil(column.data.length * 0.6)
        ) {
          var bad = column.numeric.filter(function (cell) {
            var style = cs(cell);
            var right = alignsRight(style.textAlign, style.direction);
            var tabular = /tabular-nums/i.test(style.fontVariantNumeric || "");
            return !right || !tabular;
          });
          if (bad.length) {
            var firstStyle = cs(bad[0]);
            push(
              "layout-12",
              bad[0],
              "numeric column " + key + ": " + bad.length + "/" + column.numeric.length +
                " cells lack right alignment or tabular-nums (text-align=" +
                firstStyle.textAlign + ", font-variant-numeric=" +
                (firstStyle.fontVariantNumeric || "normal") + ")"
            );
          }
        }
      });

      var dataCells = Array.prototype.filter.call(table.querySelectorAll("td"), isVisible);
      for (var dc = 0; dc < dataCells.length; dc += 1) {
        var dataCell = dataCells[dc];
        var dataText = clean(dataCell.innerText || dataCell.textContent || "");
        if (
          dataText.length >= 2 &&
          dataText.length <= 28 &&
          !/[\n\r]/.test(dataText) &&
          dataCell.children.length === 0
        ) {
          var cellStyle = cs(dataCell);
          if (cellStyle.whiteSpace === "nowrap") continue;
          var lineH = getLineHeight(cellStyle);
          /* Count the text's lines, not the cell box: a neighbour can set the row height. */
          var textLines = renderedLineCount(dataCell, lineH);
          if (lineH > 0 && textLines > 1) {
            push(
              "layout-09",
              dataCell,
              'wrapped table value "' + dataText + '" (' + textLines + " rendered lines)"
            );
          }
        }
      }
    }

    /* behavior-02: rows whose only interactive target covers a small part. */
    var rows = visibleChildrenMatching(document, "tr, [role='row'], li");
    for (var r = 0; r < rows.length; r += 1) {
      var row = rows[r];
      if (row.closest("nav") || row.closest("[role='navigation']")) continue;
      if (
        row.matches("[role='button'], [role='link']") ||
        row.hasAttribute("onclick") ||
        row.onclick ||
        row.tabIndex >= 0
      ) {
        continue;
      }
      var controls = visibleChildrenMatching(
        row,
        "a, button, input, select, textarea, [role='button'], [role='link']"
      ).filter(function (control) {
        return control !== row;
      });
      if (controls.length !== 1) continue;
      var rowRect = row.getBoundingClientRect();
      var rowArea = rowRect.width * rowRect.height;
      if (rowArea < 4000 || rowRect.width < 140) continue;
      var controlRect = controls[0].getBoundingClientRect();
      var left = Math.max(rowRect.left, controlRect.left);
      var right = Math.min(rowRect.right, controlRect.right);
      var top = Math.max(rowRect.top, controlRect.top);
      var bottom = Math.min(rowRect.bottom, controlRect.bottom);
      var hitArea = Math.max(0, right - left) * Math.max(0, bottom - top);
      var coverage = rowArea ? hitArea / rowArea : 0;
      if (coverage < 0.7) {
        push(
          "behavior-02",
          row,
          "interactive target covers " + Math.round(coverage * 100) + "% of the row; row has no click/role/tabindex"
        );
      }
    }

    /* behavior-09: computed hidden scrollbars on scrollable elements and CSS rules. */
    hiddenScrollbarSelectors().forEach(function (sel) {
      push("behavior-09", sel, "stylesheet hides ::-webkit-scrollbar");
    });
    for (var sc = 0; sc < visible.length; sc += 1) {
      var scrollEl = visible[sc];
      if (cs(scrollEl).scrollbarWidth === "none") {
        var scrollable =
          scrollEl === document.documentElement ||
          scrollEl === document.body ||
          scrollEl.scrollHeight > scrollEl.clientHeight + 1 ||
          scrollEl.scrollWidth > scrollEl.clientWidth + 1;
        if (scrollable) {
          push("behavior-09", scrollEl, "computed scrollbar-width: none");
        }
      }
    }

    /* Page-wide copy checks (visible text only). */
    var pageText = document.body ? clean(document.body.innerText || "") : "";
    function pageMatches(rule, pattern) {
      var seen = new Set();
      var matcher = new RegExp(pattern.source, pattern.flags.indexOf("g") === -1 ? pattern.flags + "g" : pattern.flags);
      var match;
      /* Every distinct phrase is counted, however many there are; push() caps the listing. */
      while ((match = matcher.exec(pageText)) !== null) {
        var value = clean(match[0]);
        if (!seen.has(value)) {
          seen.add(value);
          push(rule, "body", 'visible text: "' + value + '"');
        }
        if (match.index === matcher.lastIndex) matcher.lastIndex += 1;
      }
    }
    pageMatches(
      "copy-11",
      /\b(?:(?<!\d[,.])\d[\d,.]{0,31}\+?\s*(?:happy\s+)?(?:customers|users|teams|businesses|companies|countries|reviews|ratings?)|\d+(?:\.\d+)?x\s+(?:faster|better|more\s+productive|cheaper|higher|lower)|(?:trusted|loved)\s+by\s+\d[\d,.]{0,31}\+?|\d+(?:\.\d+)?\s*%\s+(?:faster|uptime|satisfaction|less\s+churn)|(?<!\d[,.])\d[\d,.]{0,31}\+?\s+(?:five|5)[- ]star\s+reviews)\b/i
    );
    pageMatches(
      "copy-12",
      /\b(?:seamless(?:ly)?|supercharg(?:e|ed|ing)|elevat(?:e|ing)|effortless(?:ly)?|cutting[- ]edge|unleash(?:ing)?|empower(?:ing)?|revolutioniz(?:e|ing)|game[- ]chang(?:er|ing)|next[- ]level|transformative|state[- ]of[- ]the[- ]art|ai[- ]powered)\b/i
    );
    pageMatches(
      "copy-13",
      /\b(?:oops\b|something went wrong|an error occurred|an unexpected error|unknown error|unexpected error)\b/i
    );
    pageMatches(
      "copy-14",
      /\b(?:good morning|good afternoon|good evening|welcome back|hello,?\s+(?:there|again|friend))\b/i
    );

    /* Document-level horizontal overflow. */
    var docWidth = document.documentElement.scrollWidth;
    if (docWidth > window.innerWidth + 1) {
      push(
        "layout-11",
        document.body || document.documentElement,
        "document horizontal overflow (" + docWidth + "px > " + window.innerWidth + "px viewport)"
      );
    }

    var sortedFamilies = Array.from(fontFamilies).sort();
    var mainContent = document.querySelector("main, [role='main']");
    var mainWidth =
      mainContent && isVisible(mainContent)
        ? Math.round(mainContent.getBoundingClientRect().width * 10) / 10
        : null;

    return {
      tool: "ui-design/audit_browser.js",
      version: 1,
      url: window.location.href,
      title: document.title,
      viewport: {
        width: window.innerWidth,
        height: window.innerHeight,
        devicePixelRatio: window.devicePixelRatio || 1
      },
      summary: {
        /* total and byRule count every candidate, including those past the
           per-rule display cap; displayed is the length of findings[]. */
        total: Object.keys(findingCounts).reduce(function (sum, rule) {
          return sum + findingCounts[rule];
        }, 0),
        displayed: findings.length,
        byRule: findingCounts,
        rulesWithMoreCandidates: Object.keys(findingCounts).filter(function (rule) {
          return findingCounts[rule] > MAX_PER_RULE;
        }),
        note: "Advisory candidates only; confirm visually and against project rules."
      },
      findings: findings,
      facts: {
        uniqueFontSizes: sortedSizes,
        uniqueFontFamilies: sortedFamilies,
        filledPrimaryCandidates: filledButtons.length,
        filledPrimarySelectors: filledButtons.slice(0, 10).map(function (item) {
          return { selector: selectorFor(item.el), label: item.label };
        }),
        mainContentWidth: mainWidth,
        allTextSizeCount: sortedSizes.length,
        /* Elements whose checks stopped part way (a form control shadowing a DOM member they
           use): candidates found before the stop are listed, later checks did not run. */
        skippedElements: skippedElements.slice(0, 10),
        skippedElementCount: skippedElements.length,
        implementedRules: RULE_IDS
      }
    };
  }

  function watchLayoutShift(ms) {
    return new Promise(function (resolve) {
      if (typeof PerformanceObserver === "undefined") {
        resolve({ supported: false, cls: 0, entries: [] });
        return;
      }
      /* observe() does not throw for an unknown entry type; it silently does
         nothing. Check the type first so "no shifts" is never reported for a
         measurement that did not happen. */
      var supportedTypes = PerformanceObserver.supportedEntryTypes || [];
      if (supportedTypes.indexOf("layout-shift") === -1) {
        resolve({ supported: false, cls: 0, entries: [] });
        return;
      }
      var shifts = [];
      var entries = [];
      var observer;
      function take(list) {
        (list || []).forEach(function (entry) {
          if (!entry.hadRecentInput) {
            shifts.push({ value: entry.value, startTime: entry.startTime });
            entries.push({
              value: Math.round(entry.value * 10000) / 10000,
              startTime: Math.round(entry.startTime)
            });
          }
        });
      }
      try {
        observer = new PerformanceObserver(function (list) {
          take(list.getEntries());
        });
        observer.observe({ type: "layout-shift", buffered: true });
      } catch (err) {
        resolve({ supported: false, cls: 0, entries: [], error: String(err) });
        return;
      }
      window.setTimeout(function () {
        try {
          /* Shifts queued after the last callback are delivered only through takeRecords(), and
             disconnect() drops them: read them first, through the same filter. */
          if (typeof observer.takeRecords === "function") take(observer.takeRecords());
        } catch (err) {
          /* ignore */
        }
        try {
          observer.disconnect();
        } catch (err) {
          /* ignore */
        }
        shifts.sort(function (a, b) {
          return a.startTime - b.startTime;
        });
        resolve({
          supported: true,
          cls: Math.round(sessionWindowCls(shifts) * 10000) / 10000,
          entries: entries
        });
      }, ms || 1500);
    });
  }

  audit.watchLayoutShift = watchLayoutShift;
  audit.ruleIds = RULE_IDS.slice();

  if (typeof module !== "undefined" && module.exports) {
    module.exports = audit;
  }
  root.__uiAudit = audit;
})(typeof window !== "undefined" ? window : globalThis);
