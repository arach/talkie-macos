import { PreviewReveal } from "./preview-reveal.js";
import { Compartment, EditorSelection, EditorState, RangeSetBuilder, StateEffect, StateField } from "@codemirror/state";
import { defaultKeymap, history, historyKeymap, indentWithTab, redo, redoDepth, undo, undoDepth } from "@codemirror/commands";
import { markdown } from "@codemirror/lang-markdown";
import { bracketMatching, defaultHighlightStyle, syntaxHighlighting, syntaxTree } from "@codemirror/language";
import { Decoration, EditorView, ViewPlugin, WidgetType, drawSelection, dropCursor, highlightActiveLine, highlightSpecialChars, keymap, placeholder } from "@codemirror/view";
const handlerName = "talkieEditor";
const placeholderCompartment = new Compartment();
const appearanceCompartment = new Compartment();
const editableCompartment = new Compartment();
const setReviewRangesEffect = StateEffect.define();
const clearReviewRangesEffect = StateEffect.define();
function post(message) {
    try {
        window.webkit?.messageHandlers?.[handlerName]?.postMessage(message);
    }
    catch (error) {
        console.debug("Talkie editor bridge unavailable", error);
    }
}
function clamp(value, min, max) {
    return Math.max(min, Math.min(max, value));
}
function cssString(value, fallback) {
    return typeof value === "string" && value.length > 0 ? value : fallback;
}
function cssNumber(value, fallback) {
    return Number.isFinite(value) ? value : fallback;
}
function makeAppearance(config = {}) {
    const text = cssString(config.textColor, "#232423");
    const muted = cssString(config.mutedTextColor, "rgba(35,36,35,0.52)");
    const accent = cssString(config.accentColor, "#9A6A22");
    const selection = cssString(config.selectionColor, "rgba(154,106,34,0.22)");
    const deletion = cssString(config.deletionColor, "rgba(196,58,28,0.18)");
    const deletionBorder = cssString(config.deletionBorderColor, "rgba(196,58,28,0.40)");
    const insertion = cssString(config.insertionColor, "rgba(57,128,74,0.18)");
    const insertionBorder = cssString(config.insertionBorderColor, "rgba(57,128,74,0.40)");
    const widgetBackground = cssString(config.widgetBackgroundColor, "rgba(248,248,247,0.96)");
    const fontSize = cssNumber(config.fontSize, 14);
    const lineHeight = cssNumber(config.lineHeight, 1.58);
    return EditorView.theme({
        "&": {
            height: "100%",
            color: text,
            background: "transparent",
            fontSize: `${fontSize}px`,
        },
        "&.cm-focused": { outline: "none" },
        ".cm-scroller": {
            height: "100%",
            overflow: "auto",
            fontFamily: 'ui-sans-serif, -apple-system, BlinkMacSystemFont, "SF Pro Text", Inter, sans-serif',
            lineHeight: String(lineHeight),
        },
        ".cm-content": {
            minHeight: "100%",
            padding: "0",
            caretColor: accent,
        },
        ".cm-line": {
            padding: "0",
        },
        ".cm-placeholder": {
            color: muted,
        },
        ".cm-selectionBackground, &.cm-focused .cm-selectionBackground": {
            backgroundColor: selection,
        },
        ".cm-cursor": {
            borderLeftColor: accent,
            borderLeftWidth: "1.5px",
        },
        ".cm-activeLine": {
            backgroundColor: "transparent",
        },
        ".cm-specialChar": {
            color: muted,
            border: "none",
        },
        ".tok-heading": {
            color: text,
            fontFamily: 'Newsreader, "Iowan Old Style", Georgia, serif',
            fontWeight: "500",
        },
        ".tok-emphasis": { fontStyle: "italic" },
        ".tok-strong": { fontWeight: "650" },
        ".tok-link": { color: accent, textDecoration: "underline", textUnderlineOffset: "2px" },
        ".tok-monospace": {
            fontFamily: '"JetBrains Mono", ui-monospace, "SF Mono", Menlo, monospace',
            fontSize: "0.92em",
        },
        ".talkie-review": {
            borderRadius: "3px",
            padding: "0 1px",
            boxDecorationBreak: "clone",
            WebkitBoxDecorationBreak: "clone",
        },
        ".talkie-review-insertion": {
            backgroundColor: insertion,
            boxShadow: `inset 0 -1px 0 ${insertionBorder}`,
        },
        ".talkie-review-deletion": {
            backgroundColor: deletion,
            boxShadow: `inset 0 -1px 0 ${deletionBorder}`,
            textDecoration: "line-through",
            textDecorationColor: deletionBorder,
        },
        ".talkie-review-replacement": {
            backgroundColor: selection,
            boxShadow: `inset 0 -1px 0 ${accent}`,
        },
        ".talkie-review-widget": {
            display: "inline-flex",
            alignItems: "center",
            gap: "2px",
            marginLeft: "4px",
            padding: "1px 3px",
            verticalAlign: "1px",
            border: `0.5px solid ${accent}`,
            borderRadius: "3px",
            background: widgetBackground,
            color: accent,
            fontFamily: '"JetBrains Mono", ui-monospace, "SF Mono", Menlo, monospace',
            fontSize: "9px",
            fontWeight: "600",
            letterSpacing: "0.08em",
            userSelect: "none",
        },
        ".talkie-review-widget button": {
            border: "0",
            background: "transparent",
            color: "inherit",
            font: "inherit",
            padding: "0 2px",
            cursor: "pointer",
        },
        ".talkie-review-widget button:hover": {
            background: selection,
        },
    });
}
class ReviewWidget extends WidgetType {
    constructor(id, kind) {
        super();
        this.id = id;
        this.kind = kind;
    }
    eq(other) {
        return other.id === this.id && other.kind === this.kind;
    }
    toDOM() {
        const wrap = document.createElement("span");
        wrap.className = "talkie-review-widget";
        wrap.contentEditable = "false";
        wrap.dataset.reviewId = this.id;
        wrap.dataset.reviewKind = this.kind;
        wrap.setAttribute("aria-label", "Review change");
        const accept = document.createElement("button");
        accept.type = "button";
        accept.textContent = "✓";
        accept.title = "Accept change";
        accept.addEventListener("click", (event) => {
            event.preventDefault();
            event.stopPropagation();
            post({ type: "reviewAction", id: this.id, action: "accept" });
        });
        const reject = document.createElement("button");
        reject.type = "button";
        reject.textContent = "×";
        reject.title = "Reject change";
        reject.addEventListener("click", (event) => {
            event.preventDefault();
            event.stopPropagation();
            post({ type: "reviewAction", id: this.id, action: "reject" });
        });
        wrap.append(accept, reject);
        return wrap;
    }
    ignoreEvent() {
        return false;
    }
}
function buildReviewDecorations(ranges, docLength) {
    const builder = new RangeSetBuilder();
    const normalized = Array.isArray(ranges)
        ? ranges
            .map((range, index) => {
            const from = clamp(Number(range.from) || 0, 0, docLength);
            const to = clamp(Number(range.to) || from, from, docLength);
            return {
                id: String(range.id ?? index),
                kind: String(range.kind ?? "replacement"),
                from,
                to,
            };
        })
            .sort((a, b) => a.from - b.from || a.to - b.to)
        : [];
    for (const range of normalized) {
        const kindClass = range.kind === "deletion"
            ? "talkie-review-deletion"
            : range.kind === "insertion"
                ? "talkie-review-insertion"
                : "talkie-review-replacement";
        if (range.to > range.from) {
            builder.add(range.from, range.to, Decoration.mark({
                class: `talkie-review ${kindClass}`,
                attributes: { "data-review-id": range.id },
            }));
        }
        builder.add(range.to, range.to, Decoration.widget({
            widget: new ReviewWidget(range.id, range.kind),
            side: 1,
        }));
    }
    return builder.finish();
}
const reviewField = StateField.define({
    create() {
        return Decoration.none;
    },
    update(value, transaction) {
        let next = value.map(transaction.changes);
        for (const effect of transaction.effects) {
            if (effect.is(setReviewRangesEffect)) {
                next = buildReviewDecorations(effect.value, transaction.state.doc.length);
            }
            else if (effect.is(clearReviewRangesEffect)) {
                next = Decoration.none;
            }
        }
        return next;
    },
    provide(field) {
        return EditorView.decorations.from(field);
    },
});
const nativeFocusBridge = EditorView.domEventHandlers({
    focus() {
        post({ type: "focus" });
    },
    blur() {
        post({ type: "blur" });
    },
    mousedown() {
        post({ type: "focus" });
    },
    touchstart() {
        post({ type: "focus" });
    },
});
const updateBridgePlugin = ViewPlugin.fromClass(class {
    update(update) {
        if (update.docChanged) {
            post({
                type: "change",
                text: update.state.doc.toString(),
                canUndo: undoDepth(update.state) > 0,
                canRedo: redoDepth(update.state) > 0,
            });
        }
        if (update.selectionSet || update.docChanged) {
            const selection = update.state.selection.main;
            post({
                type: "selection",
                anchor: selection.anchor,
                head: selection.head,
                from: selection.from,
                to: selection.to,
                empty: selection.empty,
            });
        }
    }
});
function makeState(doc = "") {
    return EditorState.create({
        doc,
        extensions: [
            __tkKeys,
            history(),
            highlightSpecialChars(),
            drawSelection(),
            dropCursor(),
            bracketMatching(),
            highlightActiveLine(),
            markdown(),
            syntaxHighlighting(defaultHighlightStyle, { fallback: true }),
            EditorView.lineWrapping,
            nativeFocusBridge,
            keymap.of([indentWithTab, ...defaultKeymap, ...historyKeymap]),
            placeholderCompartment.of(placeholder("")),
            appearanceCompartment.of(makeAppearance()),
            editableCompartment.of(EditorView.editable.of(true)),
            reviewField,
            updateBridgePlugin,
            __tkMd, __tkFocusField, __tkFocusPlugin, __tkReviewField, __tkPartialField, __tkTitleField, __tkCaretPlugin,
        ],
    });
}
// Existing Compose extensions recovered from the shipped artifact.
var __tkLineCls = { ATXHeading1: "md-h1", ATXHeading2: "md-h2", ATXHeading3: "md-h3", ATXHeading4: "md-h4", ATXHeading5: "md-h5", ATXHeading6: "md-h6", SetextHeading1: "md-h1", SetextHeading2: "md-h2", Blockquote: "md-quote", FencedCode: "md-codeblock", CodeBlock: "md-codeblock", HorizontalRule: "md-rule" };
var __tkMarkCls = { HeaderMark: "md-mark", EmphasisMark: "md-mark", CodeMark: "md-mark", QuoteMark: "md-mark", LinkMark: "md-mark", ListMark: "md-mark md-list-mark", URL: "md-mark md-url", CodeInfo: "md-mark", StrikethroughMark: "md-mark", TaskMarker: "md-mark" };
function __tkMdDecos(Z) { let $ = [], J = Z.state, X = J.doc, Q = syntaxTree(J), K = new Set; function Y(U, q) { let G = X.lineAt(U).number, W = X.lineAt(Math.max(U, q)).number; for (let z = G; z <= W; z++) {
    let O = X.line(z).from, H = O + ":" + arguments[2];
    if (K.has(H))
        continue;
    K.add(H);
    $.push(Decoration.line({ class: arguments[2] }).range(O));
} } for (let { from: U, to: q } of Z.visibleRanges)
    Q.iterate({ from: U, to: q, enter(G) { let W = G.name, z = __tkLineCls[W]; if (z)
            Y(G.from, G.to, z); if (W === "ListItem")
            Y(G.from, G.to, "md-list"); if (W === "InlineCode" && G.to > G.from)
            $.push(Decoration.mark({ class: "md-code" }).range(G.from, G.to)); let O = __tkMarkCls[W]; if (O && G.to > G.from)
            $.push(Decoration.mark({ class: O }).range(G.from, G.to)); } }); return Decoration.set($, !0); }
var __tkMd = ViewPlugin.fromClass(class {
    constructor(Z) { this.decorations = __tkMdDecos(Z); }
    update(Z) { if (Z.docChanged || Z.viewportChanged || syntaxTree(Z.startState) !== syntaxTree(Z.state))
        this.decorations = __tkMdDecos(Z.view); }
}, { decorations: Z => Z.decorations });
var __tkFocusSet = StateEffect.define(), __tkFocusField = StateField.define({ create() { return !1; }, update(Z, $) { for (let J of $.effects)
        if (J.is(__tkFocusSet))
            Z = J.value; return Z; } });
function __tkParagraph(Z) { let $ = Z.doc, J = $.lineAt(Z.selection.main.head), X = J.number, Q = J.number; if (!J.text.trim())
    return { a: X, b: Q }; while (X > 1 && $.line(X - 1).text.trim())
    X--; while (Q < $.lines && $.line(Q + 1).text.trim())
    Q++; return { a: X, b: Q }; }
function __tkCenter(Z) { if (!window.__tkTypewriter || Z.__tkPending)
    return; Z.__tkPending = !0; requestAnimationFrame(() => { Z.__tkPending = !1; if (!Z.state.field(__tkFocusField, !1))
    return; Z.dispatch({ effects: EditorView.scrollIntoView(Z.state.selection.main.head, { y: "center" }) }); }); }
var __tkFocusPlugin = ViewPlugin.fromClass(class {
    constructor(Z) { this.decorations = this.build(Z); }
    update(Z) { let $ = Z.state.field(__tkFocusField, !1), J = Z.startState.field(__tkFocusField, !1) !== $; if (Z.docChanged || Z.selectionSet || Z.viewportChanged || J)
        this.decorations = this.build(Z.view); if ($ && (Z.selectionSet || Z.docChanged || J))
        __tkCenter(Z.view); }
    build(Z) { if (!Z.state.field(__tkFocusField, !1))
        return Decoration.none; let { a: $, b: J } = __tkParagraph(Z.state), X = []; for (let Q = $; Q <= J; Q++)
        X.push(Decoration.line({ class: "tk-focus-line" }).range(Z.state.doc.line(Q).from)); return Decoration.set(X); }
}, { decorations: Z => Z.decorations });
function __tkSetFocusMode(Z) { let $ = ensureView(), J = Boolean(Z); document.body.classList.toggle("tk-focus", J); $.dispatch({ effects: __tkFocusSet.of(J) }); if (J)
    __tkCenter($); }
class __tkGhost extends WidgetType {
    constructor(Z) { super(); this.text = Z; }
    eq(Z) { return Z.text === this.text; }
    toDOM() { let Z = document.createElement("span"); Z.className = "tk-review-ghost"; Z.textContent = this.text; Z.setAttribute("aria-label", "Removed: " + this.text); return Z; }
    ignoreEvent() { return !0; }
}
var __tkReviewSet = StateEffect.define(), __tkReviewing = !1;
var __tkReviewField = StateField.define({ create() { return Decoration.none; }, update(Z, $) { Z = Z.map($.changes); for (let J of $.effects)
        if (J.is(__tkReviewSet)) {
            let X = J.value, Q = [], K = $.state.doc.length;
            if (X) {
                for (let Y of X.insertions || []) {
                    let U = clamp(Number(Y.from) || 0, 0, K), q = clamp(Number(Y.to) || 0, U, K);
                    if (q > U)
                        Q.push(Decoration.mark({ class: "tk-review-insert" }).range(U, q));
                }
                for (let Y of X.deletions || []) {
                    let U = clamp(Number(Y.at) || 0, 0, K), q = String(Y.text || "");
                    if (q)
                        Q.push(Decoration.widget({ widget: new __tkGhost(q), side: -1 }).range(U));
                }
            }
            Z = Decoration.set(Q, !0);
        } return Z; }, provide(Z) { return EditorView.decorations.from(Z); } });
function __tkSetReviewMarkup(Z) { __tkReviewing = Boolean(Z); document.body.classList.toggle("tk-reviewing", __tkReviewing); ensureView().dispatch({ effects: __tkReviewSet.of(Z || null) }); }
var __tkKeys = keymap.of([{ key: "Escape", run() { post({ type: "command", name: "escape" }); return !1; } }, { key: "Mod-Enter", run() { if (!__tkReviewing)
            return !1; post({ type: "command", name: "accept" }); return !0; } }]);
// The preview types in as bursts. Each new run of graphemes arrives gray and
// inks over 0.9 s (CSS tk-fresh); a finished run folds back into plain text,
// so a long dictation does not accumulate spans. The caret holds steady while
// a burst is typing and blinks while Talkie listens for the next one.
function __tkTrimPreview(dom, keep) {
    let seen = 0;
    for (const node of [...dom.childNodes]) {
        const length = (node.textContent || "").length;
        if (seen >= keep) node.remove();
        else if (seen + length > keep) node.textContent = (node.textContent || "").slice(0, keep - seen);
        seen += length;
    }
}
class __tkPartialW extends WidgetType {
    constructor(Z, typing = false) { super(); this.text = Z; this.typing = typing; }
    eq(Z) { return Z.text === this.text && Z.typing === this.typing; }
    toDOM() {
        let Z = document.createElement("span");
        Z.className = "tk-partial";
        Z.classList.toggle("tk-typing", this.typing);
        Z.textContent = this.text;
        Z.setAttribute("aria-live", "polite");
        Z.addEventListener("animationend", event => {
            const run = event.target;
            if (run !== Z && run.classList?.contains("tk-fresh")) run.replaceWith(document.createTextNode(run.textContent || ""));
        });
        return Z;
    }
    updateDOM(dom) {
        dom.classList.toggle("tk-typing", this.typing);
        const previous = dom.textContent || "";
        if (previous === this.text) return true;
        let shared = 0;
        while (shared < previous.length && shared < this.text.length && previous[shared] === this.text[shared]) shared++;
        if (shared < previous.length) __tkTrimPreview(dom, shared);
        const added = this.text.slice(shared);
        if (!added) return true;
        if (__tkReducedMotion?.matches) { dom.append(document.createTextNode(added)); return true; }
        const run = document.createElement("span");
        run.className = "tk-fresh";
        run.textContent = added;
        dom.append(run);
        return true;
    }
    ignoreEvent() { return !0; }
}
var __tkPartialSet = StateEffect.define();
var __tkPartialField = StateField.define({ create() { return { pos: -1, text: "", typing: !1, deco: Decoration.none }; }, update(Z, $) { let J = Z.pos >= 0 && !$.changes.empty ? $.changes.mapPos(Z.pos, 1) : Z.pos, X = Z.text, T = Z.typing, Q = !1; for (let K of $.effects)
        if (K.is(__tkPartialSet)) {
            Q = !0;
            let Y = K.value, V = Y && typeof Y === "object" ? Y.text : Y;
            T = Boolean(Y && typeof Y === "object" && Y.typing);
            if (V == null) {
                J = -1;
                X = "";
                T = !1;
            }
            else {
                if (J < 0)
                    J = $.state.selection.main.head;
                X = String(V);
            }
        } if (!Q && J === Z.pos)
        return Z; let U = J >= 0 && X ? Decoration.set([Decoration.widget({ widget: new __tkPartialW(X, T), side: 1 }).range(clamp(J, 0, $.state.doc.length))]) : Decoration.none; return { pos: J, text: X, typing: T, deco: U }; }, provide(Z) { return EditorView.decorations.from(Z, $ => $.deco); } });
const __tkReducedMotion = window.matchMedia?.("(prefers-reduced-motion: reduce)");
function __tkRenderPartial(value, typing = false) {
    const text = value == null ? null : String(value) || " ";
    ensureView().dispatch({ effects: __tkPartialSet.of(text === null ? null : { text, typing }) });
    document.body.classList.toggle("tk-dictating", text !== null);
    if (text === null) document.body.classList.remove("tk-preview-still");
}
const __tkReveal = new PreviewReveal({
    emit: __tkRenderPartial,
    hold: 3,
    speed: 90,
    reduced: () => document.hidden || Boolean(__tkReducedMotion?.matches),
});
function __tkSetPartial(value) { __tkReveal.set(value); }
function __tkFinishPartial() {
    document.body.classList.add("tk-preview-still");
    __tkReveal.finish();
}
__tkReducedMotion?.addEventListener("change", () => { if (__tkReducedMotion.matches) __tkReveal.flush(); });
document.addEventListener("visibilitychange", () => { if (document.hidden) __tkReveal.flush(); });
window.addEventListener("pagehide", () => __tkReveal.dispose());
window.addEventListener("beforeunload", () => __tkReveal.dispose());

// The first line reads as a title only when it is short and does not end like
// a sentence; a dictated opening paragraph stays body text.
function __tkLooksLikeTitle(line) {
    const text = line.trim();
    return text.length > 0 && text.length <= 60 && !/[.!?,]$/.test(text);
}
function __tkTitleDecos(state) {
    const first = state.doc.line(1);
    return __tkLooksLikeTitle(first.text) ? Decoration.set([Decoration.line({ class: "tk-title" }).range(first.from)]) : Decoration.none;
}
var __tkTitleField = StateField.define({
    create(state) { return __tkTitleDecos(state); },
    update(value, tr) { return tr.docChanged ? __tkTitleDecos(tr.state) : value; },
    provide(field) { return EditorView.decorations.from(field); },
});

var __tkCaretOn = !1, __tkCaretLast = "";
function __tkCaretPost(Z) { if (!__tkCaretOn || !Z)
    return; Z.requestMeasure({ key: "__tkCaret", read(V) { let S = V.state.selection.main, R = S.empty ? (V.coordsAtPos(S.head, 1) || V.coordsAtPos(S.head, -1)) : V.coordsAtPos(S.to, -1); return { R, empty: S.empty, h: window.innerHeight }; }, write(M) { let R = M.R, o = R ? { type: "caret", x: R.left, top: R.top, bottom: R.bottom, visible: R.bottom > 0 && R.top < M.h, empty: M.empty } : { type: "caret", x: -1, top: -1, bottom: -1, visible: !1, empty: M.empty }, k = JSON.stringify(o); if (k !== __tkCaretLast) {
        __tkCaretLast = k;
        post(o);
    } } }); }
var __tkCaretPlugin = ViewPlugin.fromClass(class {
    constructor(Z) { this.view = Z; this.f = () => __tkCaretPost(Z); document.addEventListener("scroll", this.f, { passive: !0, capture: !0 }); window.addEventListener("resize", this.f); }
    update(Z) { if (Z.selectionSet || Z.docChanged || Z.geometryChanged || Z.viewportChanged)
        __tkCaretPost(Z.view); }
    destroy() { document.removeEventListener("scroll", this.f, { capture: !0 }); window.removeEventListener("resize", this.f); }
});
function __tkSetFollowCaret(Z) { __tkCaretOn = Boolean(Z); __tkCaretLast = ""; if (__tkCaretOn)
    __tkCaretPost(ensureView()); }
let view;
function ensureView() {
    if (view)
        return view;
    const parent = document.getElementById("editor");
    view = new EditorView({
        state: makeState(""),
        parent,
    });
    document.body.classList.add("talkie-editor-ready");
    document.body.dataset.talkieEditorEngine = "codemirror6";
    return view;
}
function configure(config = {}) {
    const editor = ensureView();
    const effects = [];
    if (Object.prototype.hasOwnProperty.call(config, "placeholder")) {
        effects.push(placeholderCompartment.reconfigure(placeholder(String(config.placeholder ?? ""))));
    }
    effects.push(appearanceCompartment.reconfigure(makeAppearance(config)));
    if (Object.prototype.hasOwnProperty.call(config, "editable")) {
        effects.push(editableCompartment.reconfigure(EditorView.editable.of(Boolean(config.editable))));
    }
    editor.dispatch({ effects });
}
function getText() {
    return ensureView().state.doc.toString();
}
function setText(text) {
    const editor = ensureView();
    const nextText = String(text ?? "");
    const current = editor.state.doc.toString();
    if (current === nextText)
        return;
    const cursor = editor.state.selection.main.head;
    editor.dispatch({
        changes: { from: 0, to: editor.state.doc.length, insert: nextText },
        selection: EditorSelection.cursor(clamp(cursor, 0, nextText.length)),
    });
}
function getSelection() {
    const selection = ensureView().state.selection.main;
    return {
        anchor: selection.anchor,
        head: selection.head,
        from: selection.from,
        to: selection.to,
        empty: selection.empty,
    };
}
function setSelection(selection = {}) {
    const editor = ensureView();
    const docLength = editor.state.doc.length;
    const anchor = clamp(Number(selection.anchor ?? selection.from ?? 0), 0, docLength);
    const head = clamp(Number(selection.head ?? selection.to ?? anchor), 0, docLength);
    editor.dispatch({ selection: EditorSelection.single(anchor, head), scrollIntoView: true });
    editor.focus();
}
function insertTextAtCursor(text) {
    const editor = ensureView();
    editor.dispatch(editor.state.replaceSelection(String(text ?? "")));
    editor.focus();
}
function replaceRange(from, to, text) {
    const editor = ensureView();
    const docLength = editor.state.doc.length;
    const start = clamp(Number(from) || 0, 0, docLength);
    const end = clamp(Number(to) || start, start, docLength);
    const insert = String(text ?? "");
    editor.dispatch({
        changes: { from: start, to: end, insert },
        selection: EditorSelection.cursor(start + insert.length),
        scrollIntoView: true,
    });
    editor.focus();
}
function focusEditor() {
    ensureView().focus();
}
function blurEditor() {
    ensureView().contentDOM.blur();
}
function setReviewRanges(ranges) {
    ensureView().dispatch({ effects: setReviewRangesEffect.of(ranges) });
}
function clearReviewRanges() {
    ensureView().dispatch({ effects: clearReviewRangesEffect.of(null) });
}
function performUndo() {
    return undo(ensureView());
}
function performRedo() {
    return redo(ensureView());
}
window.TalkieEditor = {
    configure,
    getText,
    setText,
    getSelection,
    setSelection,
    insertTextAtCursor,
    replaceRange,
    focus: focusEditor,
    blur: blurEditor,
    undo: performUndo,
    redo: performRedo,
    setReviewRanges,
    clearReviewRanges,
    setFocusMode: __tkSetFocusMode,
    setFocusOptions(dim, typewriter) {
        window.__tkTypewriter = Boolean(typewriter);
        document.body.classList.toggle("tk-dim", Boolean(dim));
        document.body.classList.toggle("tk-typewriter", Boolean(typewriter));
        if (typewriter)
            __tkCenter(ensureView());
    },
    setDockAtTop(value) { document.body.classList.toggle("tk-dock-top", Boolean(value)); },
    setFollowCaret: __tkSetFollowCaret,
    setDictationPreview: __tkSetPartial,
    finishDictationPreview: __tkFinishPartial,
    setReviewMarkup: __tkSetReviewMarkup,
};
window.addEventListener("DOMContentLoaded", () => {
    ensureView();
    post({ type: "ready" });
});
