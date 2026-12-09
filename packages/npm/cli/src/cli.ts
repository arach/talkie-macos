import { Command } from "./gunshi-command";
import { closeDb } from "./db";
import { registerMemosCommand } from "./commands/memos";
import { registerDictationsCommand } from "./commands/dictations";
import { registerSearchCommand } from "./commands/search";
import { registerCapturesCommand } from "./commands/captures";
import { registerWorkflowsCommand } from "./commands/workflows";
import { registerStatsCommand } from "./commands/stats";
import { registerInstallCommand } from "./commands/install";
import { registerDataCommand } from "./commands/data";
import { registerAppCommand } from "./commands/app";
import { registerTerminalCommand } from "./commands/terminal";
import { registerCreateCommand } from "./commands/create";
import { registerDictateCommand } from "./commands/dictate";
import { registerMicCommand } from "./commands/mic";
import { registerMcpCommand } from "./commands/mcp";
import { registerSpeakCommand } from "./commands/speak";
import packageJson from "../package.json";

export function createProgram(): Command {
  const program = new Command();

  program
    .name("talkie")
    .description(
      `Voice-first productivity for macOS

  Query your voice memos, dictations, captures, and workflows from the terminal.
  Requires Talkie.app — install it with: talkie install

  Quick start:
    talkie open               open Talkie.app
    talkie agent              launch TalkieAgent in the background
    talkie doctor             check app, CLI, and companion setup
    talkie pair               show Mac Bridge pairing QR
    talkie terminal pair      configure SSH terminal access
    talkie memos              list recent voice memos
    talkie captures --limit 5 list five saved images/videos (argument is an ID)
    talkie screenshots [n]    list saved still images (screencaps/screengrabs)
    talkie clips [n]          list saved screen recordings (videos)
    talkie search <query>     full-text search across everything
    talkie stats              usage overview
    talkie install            download & install Talkie.app
    talkie upgrade            check for & install app updates`
    )
    .version(packageJson.version)
    .option("--db <path>", "override database path; capture media is read beside that database (default: production Talkie)")
    .option("--json", "force JSON output (default when piped)")
    .option("--pretty", "force human-readable output (default in terminal)");

  registerMemosCommand(program);
  registerDictationsCommand(program);
  registerSearchCommand(program);
  registerCapturesCommand(program);
  registerWorkflowsCommand(program);
  registerStatsCommand(program);
  registerInstallCommand(program);
  registerDataCommand(program);
  registerAppCommand(program);
  registerTerminalCommand(program);
  registerCreateCommand(program);
  registerDictateCommand(program);
  registerMicCommand(program);
  registerMcpCommand(program);
  registerSpeakCommand(program);

  program.hook("postAction", () => closeDb());

  return program;
}
