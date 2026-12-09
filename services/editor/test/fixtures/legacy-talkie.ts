#!/usr/bin/env bun

const [command, argument] = process.argv.slice(2);

if (command === "mcp") {
  process.stdout.write("Command not found: mcp\n");
  process.exit(1);
}

const memo = {
  id: "memo-legacy",
  title: "Legacy memo",
  text: "memo transcript",
  createdAt: "2026-09-05T12:00:00Z",
};
const dictation = {
  id: "dictation-legacy",
  text: "dictation transcript",
  createdAt: "2026-09-05T11:00:00Z",
};
const meeting = {
  id: "meeting-legacy",
  title: "Legacy meeting",
  createdAt: "2026-09-05T10:00:00Z",
};

if (command === "memos" && (!argument || argument === "--limit")) {
  process.stdout.write(JSON.stringify([memo]));
} else if (command === "memos" && argument === memo.id) {
  process.stdout.write(JSON.stringify({ ...memo, type: "memo" }));
} else if (command === "dictations" && (!argument || argument === "--limit")) {
  process.stdout.write(JSON.stringify([dictation]));
} else if (command === "dictations" && argument === dictation.id) {
  process.stdout.write(JSON.stringify({ ...dictation, type: "dictation" }));
} else if (command === "search" && process.argv.includes("meeting")) {
  process.stdout.write(JSON.stringify([meeting]));
} else {
  process.stderr.write("private path and transcript must not escape\n");
  process.exit(1);
}
