import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import ts from "typescript";
import { shippedBundle } from "./shipped-fixture";

const aliases: Record<string,string> = {
  x:"Decoration", G0:"ViewPlugin", i:"syntaxTree", d:"StateEffect", j0:"StateField",
  P:"EditorView", N:"EditorSelection", K1:"clamp", P0:"ensureView", P5:"post", S0:"WidgetType", t5:"keymap",
};
function extensions(source: string) {
  const start=source.indexOf("var __tkLineCls");
  const end=source.indexOf("var h8;",start);
  return source.slice(start,end);
}
function parse(source: string) { return ts.createSourceFile("editor.js",source,ts.ScriptTarget.Latest,true,ts.ScriptKind.JS); }
function isPropertyName(node: ts.Identifier) {
  const parent=node.parent;
  return (ts.isPropertyAccessExpression(parent) && parent.name===node)
    || ((ts.isPropertyAssignment(parent) || ts.isMethodDeclaration(parent)) && parent.name===node);
}
// Rename symbol references, never wire keys, property accesses or literal text.
// This is also a regression guard against the original textual x -> Decoration bug.
function renameReferences(source: ts.SourceFile) {
  return ts.transform(source,[context => root => {
    const visit: ts.Visitor = node => {
      if (ts.isIdentifier(node) && aliases[node.text] && !isPropertyName(node)) {
        return ts.factory.createIdentifier(aliases[node.text]);
      }
      return ts.visitEachChild(node,visit,context);
    };
    return ts.visitNode(root,visit) as ts.SourceFile;
  }]).transformed[0] as ts.SourceFile;
}
const printer=ts.createPrinter({removeComments:true});
function semanticTree(node: ts.Node): unknown {
  const children: unknown[] = [];
  ts.forEachChild(node, child => { children.push(semanticTree(child)); });
  const atom = ts.isIdentifier(node) || ts.isStringLiteral(node) || ts.isNumericLiteral(node)
    || ts.isNoSubstitutionTemplateLiteral(node) ? node.text : undefined;
  return { kind: node.kind, atom, children };
}
function statements(source: ts.SourceFile) {
  const result=new Map<string,string>();
  for(const statement of source.statements) {
    let key="";
    if(ts.isFunctionDeclaration(statement)||ts.isClassDeclaration(statement)) key=statement.name?.text??"";
    else if(ts.isVariableStatement(statement)) key=statement.declarationList.declarations.map(d=>d.name.getText(source)).join(",");
    if(key.startsWith("__tk")) result.set(key,JSON.stringify(semanticTree(statement)));
  }
  return result;
}

test("all recovered extension mappings match shipped AST except explicitly changed reveal functions", () => {
  const before=statements(renameReferences(parse(extensions(shippedBundle()))));
  const after=statements(parse(readFileSync(resolve(import.meta.dir,"editor.js"),"utf8")));
  const intentionallyChanged=new Set(["__tkPartialW","__tkSetPartial","__tkPartialField"]);
  let compared=0;
  for(const [name,source] of before) {
    if(intentionallyChanged.has(name)) continue;
    expect(after.get(name),name).toBe(source); compared++;
  }
  expect(compared).toBeGreaterThan(15);
});

function caretFunction(source: string, postName: string, window: object, emitted: unknown[]) {
  const tree=parse(source);
  const node=tree.statements.find(n=>ts.isFunctionDeclaration(n)&&n.name?.text==="__tkCaretPost");
  if(!node) throw new Error("Missing caret function");
  const declaration=printer.printNode(ts.EmitHint.Unspecified,node,tree);
  return new Function("window","emit",`let __tkCaretOn=true,__tkCaretLast="";const ${postName}=emit;${declaration};return __tkCaretPost;`)(window,(value: unknown)=>emitted.push(value));
}

test("caret bridge payload matches shipped contract for visible, offscreen, missing and selected geometry", () => {
  const current=readFileSync(resolve(import.meta.dir,"editor.js"),"utf8");
  for(const [rect,empty] of [
    [{left:72,top:20,bottom:40},true], [{left:81,top:900,bottom:930},false], [null,true],
  ] as const) {
    const before: any[]=[], after: any[]=[];
    function view() { return {
      state:{selection:{main:{head:3,to:7,empty}}}, coordsAtPos:()=>rect,
      requestMeasure(config: any) { config.write(config.read(this)); },
    }; }
    const oldPost=caretFunction(extensions(shippedBundle()),"P5",{innerHeight:500},before);
    const newPost=caretFunction(current,"post",{innerHeight:500},after);
    oldPost(view()); newPost(view());
    expect(after).toEqual(before);
    expect(Object.keys(after[0]).sort()).toEqual(["type","x","top","bottom","visible","empty"].sort());
    expect(after[0].x).toBe(rect?.left??-1);
    newPost(view()); expect(after.length).toBe(1); // Unchanged geometry deduplicates.
  }
});
