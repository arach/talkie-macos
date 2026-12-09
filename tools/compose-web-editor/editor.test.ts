import { beforeAll, afterAll, expect, test } from "bun:test";
import { mkdtemp, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { buildEditor, root } from "./build";

import { JSDOM } from "jsdom";
import { shippedBundle } from "./shipped-fixture";
let directory: string, bundle: string;
beforeAll(async () => {
  directory = await mkdtemp(join(tmpdir(), "talkie-compose-editor-"));
  const output = join(directory, "editor.js"); await buildEditor(output); bundle = await readFile(output, "utf8");
});
afterAll(async () => { if (directory) await rm(directory, { recursive: true, force: true }); });
function editor(reduced = false, clocked = false, code = bundle) {
  const dom = new JSDOM('<!doctype html><body><div id="editor"></div></body>', {runScripts:"dangerously", pretendToBeVisual:true});
  const window = dom.window;
  window.Range.prototype.getClientRects = () => [];
  window.Range.prototype.getBoundingClientRect = () => ({left:0,right:0,top:0,bottom:0,width:0,height:0});
  window.matchMedia = () => ({matches: reduced, addEventListener() {}});
  const messages: any[] = [];
  window.webkit = {messageHandlers:{talkieEditor:{postMessage(value: unknown) { messages.push(JSON.parse(JSON.stringify(value))); }}}};
  let time = 0, next = 0;
  const frames = new Map<number, (time: number) => void>();
  if (clocked) {
    Object.defineProperty(window.performance, "now", {value: () => time});
    window.requestAnimationFrame = (cb: (time: number) => void) => { frames.set(++next, cb); return next; };
    window.cancelAnimationFrame = (id: number) => frames.delete(id);
  }
  window.eval(code); window.document.dispatchEvent(new window.Event("DOMContentLoaded"));
  const api = window.TalkieEditor;
  return {dom, window, api, messages, widget: () => window.document.querySelector(".tk-partial"),
    active: () => window.document.body.classList.contains("tk-dictating"),
    advance(ms: number) { time += ms; const pending = [...frames.values()]; frames.clear(); pending.forEach(cb => cb(time)); }
  };
}

test("rendered widget survives repeated empty values, text, empty correction, nil and restart", () => {
  const f = editor(true);
  try {
    for (let i=0; i<3; i++) { f.api.setDictationPreview(""); expect(f.widget()).not.toBeNull(); expect(f.active()).toBe(true); }
    const element = f.widget();
    f.api.setDictationPreview("recognized synthetic text");
    expect(f.widget().textContent).toBe("recognized synthetic text");
    expect(f.widget()).toBe(element); // Stable caret/widget DOM, not a fresh pulse each frame.
    expect(f.api.getText()).toBe("");
    f.api.setDictationPreview(""); expect(f.widget()).not.toBeNull();
    f.api.setDictationPreview(null); expect(f.widget()).toBeNull(); expect(f.active()).toBe(false);
    f.api.setDictationPreview(""); expect(f.widget()).not.toBeNull();
  } finally { f.dom.window.close(); }
});

test("rendered burst is incremental; finish flushes latest target and page disposal removes it", async () => {
  const f = editor(false, true);
  try {
    const target="recognized words arrive smoothly at the existing caret";
    f.api.setDictationPreview(target);
    expect(f.widget()).not.toBeNull();
    f.advance(40);
    expect(f.widget().textContent.trim().length).toBeGreaterThan(0);
    expect(f.widget().textContent.length).toBeLessThan(target.length);
    expect(target.startsWith(f.widget().textContent)).toBe(true);
    f.api.finishDictationPreview(); expect(f.widget().textContent).toBe(target);
    expect(f.window.document.body.classList.contains("tk-preview-still")).toBe(true);
    f.api.setDictationPreview("corrected after stop"); expect(f.widget().textContent).toBe("corrected after stop");
    expect(f.api.getText()).toBe("");
    f.window.dispatchEvent(new f.window.Event("pagehide"));
    f.advance(150); expect(f.widget()).toBeNull(); expect(f.active()).toBe(false);
    expect(f.window.document.body.classList.contains("tk-preview-still")).toBe(false);
  } finally { f.dom.window.close(); }
});

test("burst runs arrive as fresh spans that fold back into text; caret steadies while typing", () => {
  const f = editor(false, true);
  try {
    f.api.setDictationPreview("alpha beta");
    expect(f.widget().textContent.trim()).toBe("");
    f.api.setDictationPreview("alpha beta gamma");
    f.advance(30); expect(f.widget().classList.contains("tk-typing")).toBe(true);
    expect(f.widget().querySelector(".tk-fresh")).not.toBeNull();
    f.advance(1000); expect(f.widget().textContent).toBe("alpha beta gamma");
    expect(f.widget().classList.contains("tk-typing")).toBe(false);
    for (const run of [...f.widget().querySelectorAll(".tk-fresh")]) run.dispatchEvent(new f.window.Event("animationend", {bubbles:true}));
    expect(f.widget().querySelector(".tk-fresh")).toBeNull(); expect(f.widget().textContent).toBe("alpha beta gamma");
    f.api.setDictationPreview("alpha beta gimme"); expect(f.widget().textContent).toBe("alpha beta g");
  } finally { f.dom.window.close(); }
});

test("first line takes title styling only when it reads like a title", () => {
  const f = editor(true);
  try {
    const first = () => f.window.document.querySelector(".cm-content > .cm-line");
    f.api.setText("Compose polish\nBody"); expect(first().classList.contains("tk-title")).toBe(true);
    f.api.setText("Let's move the controls closer to the text.\nBody"); expect(first().classList.contains("tk-title")).toBe(false);
    f.api.setText(""); expect(first().classList.contains("tk-title")).toBe(false);
  } finally { f.dom.window.close(); }
});

test("Clear/plain typing does not inherit provisional decorations or Markdown bold; existing APIs remain", () => {
  const f = editor(true);
  try {
    for (const name of ["setFocusMode","setFocusOptions","setDockAtTop","setFollowCaret","setReviewMarkup","setReviewRanges","undo","redo"]) expect(typeof f.api[name]).toBe("function");
    f.api.setFocusMode(true); f.api.setFocusOptions(true,false); f.api.setDockAtTop(true); f.api.setFollowCaret(false);
    f.api.setReviewMarkup(null);
    for(let i=0;i<3;i++) {
      f.api.setText("**synthetic label**"); f.api.setDictationPreview("recognized preview");
      f.api.setDictationPreview(null); f.api.setText(""); f.api.insertTextAtCursor("plain synthetic text");
      expect(f.api.getText()).toBe("plain synthetic text");
      expect(f.window.document.querySelectorAll(".tok-strong,.tk-partial").length).toBe(0);
    }
  } finally { f.dom.window.close(); }
});

test("restored source retains Markdown, review, focus and caret-facing behavior", () => {
  const f = editor(true);
  try {
    f.api.setText("# Synthetic heading\n\nplain body");
    expect(f.window.document.querySelector(".md-h1")).not.toBeNull();
    f.api.setReviewMarkup({insertions:[{from:0,to:2}],deletions:[{at:2,text:"removed synthetic"}]});
    expect(f.window.document.querySelector(".tk-review-insert")).not.toBeNull();
    expect(f.window.document.querySelector(".tk-review-ghost").textContent).toBe("removed synthetic");
    f.api.setReviewMarkup(null); expect(f.window.document.querySelector(".tk-review-ghost")).toBeNull();
    f.api.setFocusMode(true); f.api.setFocusOptions(true,false); f.api.setDockAtTop(true);
    expect(f.window.document.body.classList.contains("tk-focus")).toBe(true);
    expect(f.window.document.body.classList.contains("tk-dim")).toBe(true);
    expect(f.window.document.body.classList.contains("tk-dock-top")).toBe(true);
    f.api.setSelection({anchor:3,head:3}); f.api.setDictationPreview("preview");
    expect(f.api.getSelection().head).toBe(3);
    expect(f.api.getText()).toBe("# Synthetic heading\n\nplain body");
  } finally { f.dom.window.close(); }
});

test("public editor API and bridge events remain equivalent to the prior shipped artifact", () => {
  const before=editor(true,false,shippedBundle()), after=editor(true);
  function exercise(f: ReturnType<typeof editor>) {
    const a=f.api;
    a.configure({placeholder:"synthetic placeholder",editable:true});
    a.setText("# Synthetic heading\n\nbody text");
    a.setSelection({anchor:22,head:26});
    a.setReviewRanges([{id:"review-1",kind:"replacement",from:0,to:3}]);
    f.window.document.querySelector(".talkie-review-widget button").click();
    a.clearReviewRanges();
    a.setReviewMarkup({insertions:[{from:0,to:3}],deletions:[{at:3,text:"synthetic removed"}]});
    a.setFocusMode(true); a.setFocusOptions(true,false); a.setDockAtTop(true); a.setFollowCaret(false);
    a.insertTextAtCursor("replacement"); a.undo(); a.redo();
    a.replaceRange(2,11,"checked"); a.focus(); a.blur();
    a.setDictationPreview("recognized preview");
    const preview=f.widget().textContent;
    a.setDictationPreview(null);
    f.window.document.querySelector(".cm-content").dispatchEvent(new f.window.KeyboardEvent("keydown",{key:"Escape",bubbles:true}));
    return {
      methods:Object.keys(a).filter(k=>k!=="finishDictationPreview").sort(),
      text:a.getText(), selection:a.getSelection(), classes:f.window.document.body.className,
      ghost:f.window.document.querySelector(".tk-review-ghost")?.textContent, preview,
      messages:f.messages.filter(m=>["change","selection","command","reviewAction"].includes(m.type)),
    };
  }
  try {
    expect(exercise(after)).toEqual(exercise(before));
    expect(after.messages.some(m=>m.type==="command"&&m.name==="escape")).toBe(true);
    expect(after.messages.some(m=>m.type==="reviewAction"&&m.action==="accept")).toBe(true);
  } finally {before.dom.window.close();after.dom.window.close();}
});

test("rebuilt and shipped bundles emit the same caret wire keys through the public API", async () => {
  const before=editor(true,false,shippedBundle()), after=editor(true);
  try {
    for(const f of [before,after]) { f.api.setText("synthetic caret"); f.api.setFollowCaret(true); }
    const end=Date.now()+2000;
    while(Date.now()<end && [before,after].some(f=>!f.messages.some(m=>m.type==="caret"))) await Bun.sleep(20);
    const oldCaret=before.messages.filter(m=>m.type==="caret").at(-1);
    const newCaret=after.messages.filter(m=>m.type==="caret").at(-1);
    expect(newCaret).toBeDefined(); expect(oldCaret).toBeDefined();
    expect(newCaret).toEqual(oldCaret);
    expect(Object.keys(newCaret).sort()).toEqual(["type","x","top","bottom","visible","empty"].sort());
  } finally {before.dom.window.close();after.dom.window.close();}
});

test("recording CSS retains existing ember/caret style and disables motion with Reduce Motion", async () => {
  const html=await readFile(join(root,"apps/macos/TalkieKit/Sources/TalkieKit/Resources/ComposeWebEditor/index.html"),"utf8");
  expect(html).toContain("#editor .tk-partial::after");
  expect(html).toContain("#editor .cm-line:has(.tk-partial)::before");
  expect(html).toContain("@media (prefers-reduced-motion: reduce)");
  expect(html).toContain("animation: none");
});
