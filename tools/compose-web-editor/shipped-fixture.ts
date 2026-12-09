import { readFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { resolve } from "node:path";

// Reconstruct the exact shipped artifact without Git history or an extra copy
// of its third-party runtime. The hash fails closed if either fixture changes.
export function shippedBundle(): string {
  const vendor = readFileSync(resolve(import.meta.dir,"vendor/codemirror.js"),"utf8");
  const prefix = vendor.slice(vendor.indexOf("\n")+1, vendor.lastIndexOf("\nexport {"));
  const suffix = readFileSync(resolve(import.meta.dir,"fixtures/shipped-talkie.js"),"utf8");
  const source = "(()=>{" + prefix + suffix;
  const provenance = JSON.parse(readFileSync(resolve(import.meta.dir,"vendor/provenance.json"),"utf8"));
  if (createHash("sha256").update(source).digest("hex") !== provenance.sourceSHA256) {
    throw new Error("Shipped editor fixture does not match its recorded source SHA-256");
  }
  return source;
}
